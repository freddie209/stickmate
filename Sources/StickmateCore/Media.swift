import Foundation
import StickmateAnalysis

/// What's really inside an audio file (from ffprobe).
public struct MediaInfo: Sendable, Equatable {
    public var codecName: String
    public var durationSeconds: Double
    public var bitRateKbps: Int?
    public var sampleRate: Int?
    public var bitsPerSample: Int?

    /// Actual quality, given where the file came from.
    public func quality(origin: AudioQuality.Origin) -> AudioQuality {
        let codec: AudioQuality.Codec = switch codecName {
        case let c where c.hasPrefix("pcm_"): .wav   // refined by container below
        case "flac": .flac
        case "alac": .alac
        case "mp3": .mp3
        case "aac": .aac
        case "opus": .opus
        case "vorbis": .vorbis
        default: .other
        }
        return AudioQuality(origin: origin, codec: codec, kbps: codec == .wav ? nil : bitRateKbps)
    }
}

public struct Media: Sendable {
    public var tools: ToolLocator
    public init(tools: ToolLocator = ToolLocator()) { self.tools = tools }

    public func probe(_ file: URL) async throws -> MediaInfo {
        let out = try await ProcessRunner.run(try tools.url(for: .ffprobe), [
            "-v", "error", "-select_streams", "a:0", "-print_format", "json",
            "-show_entries", "stream=codec_name,bit_rate,sample_rate,bits_per_raw_sample,bits_per_sample,duration:format=duration,bit_rate,format_name",
            file.path,
        ])
        guard let obj = try JSONSerialization.jsonObject(with: out.stdout) as? [String: Any],
              let stream = (obj["streams"] as? [[String: Any]])?.first else {
            throw StickmateError.badResponse("ffprobe couldn't read \(file.lastPathComponent)")
        }
        let format = obj["format"] as? [String: Any] ?? [:]
        let duration = Double(stream["duration"] as? String ?? "") ?? Double(format["duration"] as? String ?? "") ?? 0
        let br = Int(stream["bit_rate"] as? String ?? "") ?? Int(format["bit_rate"] as? String ?? "")
        var codec = stream["codec_name"] as? String ?? "unknown"
        if codec.hasPrefix("pcm_"), (format["format_name"] as? String)?.contains("aiff") == true { codec = "aiff" }
        let bits = Int(stream["bits_per_raw_sample"] as? String ?? "") ?? (stream["bits_per_sample"] as? Int)
        return MediaInfo(codecName: codec == "aiff" ? "pcm_aiff" : codec, durationSeconds: duration,
                         bitRateKbps: br.map { Int((Double($0) / 1000).rounded()) },
                         sampleRate: Int(stream["sample_rate"] as? String ?? ""), bitsPerSample: bits == 0 ? nil : bits)
    }

    /// Decodes to mono 44.1 kHz floats for analysis.
    public func decodeMono(_ file: URL, sampleRate: Int = 44_100) async throws -> [Float] {
        let out = try await ProcessRunner.run(try tools.url(for: .ffmpeg), [
            "-v", "error", "-nostdin", "-i", file.path, "-vn", "-ac", "1", "-ar", "\(sampleRate)", "-f", "f32le", "pipe:1",
        ])
        return out.stdout.withUnsafeBytes { raw in Array(raw.bindMemory(to: Float.self)) }
    }

    /// BPM + key for a file.
    public func analyse(_ file: URL) async throws -> (bpm: Double?, key: MusicalKey?) {
        let samples = try await decodeMono(file)
        let r = Analyzer.analyse(monoSamples: samples, sampleRate: 44_100)
        return (r.bpm, r.keyFinderIndex.flatMap { MusicalKey(keyFinderIndex: $0) })
    }
}

/// Tags written into every file.
public struct TrackTags: Sendable, Equatable {
    public var title: String
    public var artist: String
    public var genre: String?
    public var year: Int?
    public var uploader: String?
    public var comment: String?          // SoundCloud URL
    public var bpm: Double?
    public var key: MusicalKey?
    public var durationMs: Int?

    public init(title: String, artist: String, genre: String? = nil, year: Int? = nil, uploader: String? = nil,
                comment: String? = nil, bpm: Double? = nil, key: MusicalKey? = nil, durationMs: Int? = nil) {
        self.title = title; self.artist = artist; self.genre = genre; self.year = year; self.uploader = uploader
        self.comment = comment; self.bpm = bpm; self.key = key; self.durationMs = durationMs
    }

    /// ffmpeg `-metadata` pairs. ID3v2.3 frame names where ffmpeg has no friendly name.
    func ffmpegMetadata(container: String) -> [String] {
        var pairs: [(String, String)] = [("title", title), ("artist", artist)]
        if let genre, !genre.isEmpty { pairs.append(("genre", genre)) }
        if let year { pairs.append(("date", String(year))) }
        if let uploader, !uploader.isEmpty { pairs.append(("publisher", uploader)) }
        if let comment { pairs.append(("comment", comment)) }
        if container == "m4a" {
            if let bpm { pairs.append(("tmpo", String(Int(bpm.rounded())))) }
            // MP4 has no standard key atom; rekordbox re-analyses keys anyway. Keep it readable in the comment.
            if let key, let c = comment { pairs[pairs.firstIndex { $0.0 == "comment" }!] = ("comment", "\(key.camelot) · \(c)") }
        } else {
            if let bpm { pairs.append(("TBPM", bpm == bpm.rounded() ? String(Int(bpm)) : String(format: "%.2f", bpm))) }
            if let key { pairs.append(("TKEY", key.musicalName)) }
            if let durationMs { pairs.append(("TLEN", String(durationMs))) }
        }
        return pairs.flatMap { ["-metadata", "\($0.0)=\($0.1)"] }
    }
}

extension Media {
    /// Writes the final file: converts only when the plan says so, embeds artwork + tags.
    public func render(source: URL, plan: OutputPlan, tags: TrackTags, artwork: URL?, to destination: URL,
                       sourceBits: Int? = nil) async throws {
        let ext: String
        var codecArgs: [String]
        switch plan {
        case .keep(let e):
            ext = e
            codecArgs = ["-c:a", "copy"]
        case .mp3(let kbps):
            ext = "mp3"
            codecArgs = ["-c:a", "libmp3lame", "-b:a", "\(kbps)k", "-ar", "44100"]
        case .aiff:
            ext = "aiff"
            codecArgs = ["-c:a", (sourceBits ?? 16) > 16 ? "pcm_s24be" : "pcm_s16be"]
        }
        precondition(destination.pathExtension == ext, "destination must end in .\(ext)")

        var args = ["-v", "error", "-nostdin", "-y", "-i", source.path]
        if let artwork { args += ["-i", artwork.path] }
        args += ["-map", "0:a:0"]
        if artwork != nil { args += ["-map", "1:0", "-c:v", "copy", "-disposition:v:0", "attached_pic"] }
        args += codecArgs
        args += ["-map_metadata", "-1"]   // drop the uploader's junk tags; we write clean ones
        args += tags.ffmpegMetadata(container: ext)
        switch ext {
        case "mp3": args += ["-id3v2_version", "3", "-write_id3v1", "0"]
        case "aiff": args += ["-write_id3v2", "1", "-id3v2_version", "3"]
        case "m4a": args += ["-movflags", "+faststart"]
        default: break
        }
        if artwork != nil && ext != "m4a" {
            args += ["-metadata:s:v", "title=Album cover", "-metadata:s:v", "comment=Cover (front)"]
        }
        let tmp = destination.deletingLastPathComponent()
            .appendingPathComponent(".\(destination.deletingPathExtension().lastPathComponent).partial.\(ext)")
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try await ProcessRunner.run(try tools.url(for: .ffmpeg), args + [tmp.path])
        // Atomic replace so a crash never leaves a half-written file in the library.
        if FileManager.default.fileExists(atPath: destination.path) {
            _ = try FileManager.default.replaceItemAt(destination, withItemAt: tmp)
        } else {
            try FileManager.default.moveItem(at: tmp, to: destination)
        }
    }

    /// Fetches artwork and makes a ≤1000 px JPEG (big enough for any deck screen, small enough to stay light).
    public func prepareArtwork(from url: String, workDir: URL) async -> URL? {
        guard let remote = URL(string: url) else { return nil }
        do {
            let (data, resp) = try await URLSession.shared.data(from: remote)
            guard (resp as? HTTPURLResponse)?.statusCode == 200, !data.isEmpty else { return nil }
            let raw = workDir.appendingPathComponent("art-\(UUID().uuidString)")
            let jpg = raw.appendingPathExtension("jpg")
            try data.write(to: raw)
            defer { try? FileManager.default.removeItem(at: raw) }
            let sips = URL(fileURLWithPath: "/usr/bin/sips")
            let dims = try await ProcessRunner.run(sips, ["-g", "pixelWidth", "-g", "pixelHeight", raw.path])
            let biggest = String(decoding: dims.stdout, as: UTF8.self)
                .split(separator: "\n").compactMap { $0.split(separator: ":").last.flatMap { Int($0.trimmingCharacters(in: .whitespaces)) } }
                .max() ?? 0
            // Only ever shrink. A small cover is never blown up.
            let resize = biggest > 1000 ? ["-Z", "1000"] : []
            try await ProcessRunner.run(sips, resize + ["-s", "format", "jpeg", "-s", "formatOptions", "85",
                                                        raw.path, "--out", jpg.path])
            return jpg
        } catch {
            return nil
        }
    }
}
