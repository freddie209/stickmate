import Foundation

/// Talks to SoundCloud through yt-dlp. yt-dlp is maintained by a large community and updated
/// quickly when SoundCloud changes, and Stickmate can update it in-app.
public struct SoundCloudClient: Sendable {
    public var tools: ToolLocator
    /// SoundCloud session token from the in-app sign-in (stored in the Keychain). nil = signed out.
    public var oauthToken: String?

    public init(tools: ToolLocator = ToolLocator(), oauthToken: String? = nil) {
        self.tools = tools
        self.oauthToken = oauthToken
    }

    /// Reads a playlist's tracks, in order. Fast: doesn't fetch each track's details.
    public func playlist(url: String) async throws -> SoundCloudPlaylist {
        let out = try await ytdlp(["-J", "--flat-playlist", url])
        return try SoundCloudPlaylist(ytdlpJSON: out.stdout)
    }

    /// Full details for one exact track, including which formats this account can get.
    public func track(url: String) async throws -> SoundCloudTrack {
        // --ignore-no-formats-error: still get title/artist for tracks we can't download (DRM etc.).
        let out = try await ytdlp(["-J", "--no-playlist", "--ignore-no-formats-error", url])
        var t = try SoundCloudTrack(ytdlpJSON: out.stdout)
        t.drmProtected = out.stderr.lowercased().contains("drm")
        return t
    }

    /// Downloads exactly this format of exactly this track. Returns the downloaded file.
    /// Resumes partial downloads left in `folder` from a previous attempt.
    public func download(track: SoundCloudTrack, format: SoundCloudFormat, into folder: URL) async throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // A stream sent in pieces (HLS — most SoundCloud streams, and every long DJ set) can't be
        // resumed: yt-dlp would add the pieces again onto the half-finished file and break it.
        // So those always start clean; a plain file download still resumes.
        if format.isStreamedInPieces { Self.removeLeftovers(of: track.id, in: folder) }
        do {
            return try await downloadOnce(track: track, format: format, into: folder)
        } catch let e as StickmateError where Self.isBrokenLeftover(e) {
            // The half-finished file from an earlier try was broken: throw it away and start again, once.
            Self.removeLeftovers(of: track.id, in: folder)
            return try await downloadOnce(track: track, format: format, into: folder)
        }
    }

    static func removeLeftovers(of id: String, in folder: URL) {
        let fm = FileManager.default
        for f in (try? fm.contentsOfDirectory(atPath: folder.path)) ?? [] where f.hasPrefix("sc\(id).") {
            try? fm.removeItem(at: folder.appendingPathComponent(f))
        }
    }

    /// yt-dlp/ffmpeg couldn't read the downloaded file — typically a broken half-finished download.
    static func isBrokenLeftover(_ e: StickmateError) -> Bool {
        guard case .processFailed(_, _, let message) = e else { return false }
        let m = message.lowercased()
        return m.contains("invalid data found when processing input") || (m.contains("postprocessing") && m.contains("error opening input"))
    }

    private func downloadOnce(track: SoundCloudTrack, format: SoundCloudFormat, into folder: URL) async throws -> URL {
        let template = folder.appendingPathComponent("sc\(track.id).%(ext)s").path
        let out = try await ytdlp([
            "--no-playlist", "-f", format.formatID,
            "--continue", "--no-part", "--retries", "5", "--fragment-retries", "10",
            "--no-mtime", "--no-post-overwrites",
            "-o", template, "--print", "after_move:%(id)s\t%(filepath)s",
            track.url.isEmpty ? "https://api.soundcloud.com/tracks/\(track.id)" : track.url,
        ])
        let line = String(decoding: out.stdout, as: UTF8.self)
            .split(separator: "\n").last.map(String.init) ?? ""
        let parts = line.split(separator: "\t", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { throw StickmateError.badResponse("yt-dlp didn't report the file it saved") }
        // Guard against any redirect to a different track.
        guard parts[0] == track.id else {
            try? FileManager.default.removeItem(atPath: parts[1])
            throw StickmateError.trackUnavailable("SoundCloud returned a different track (\(parts[0])) — skipped, nothing substituted.")
        }
        return URL(fileURLWithPath: parts[1])
    }

    /// Your playlists, the playlists you've liked, and your Likes — from your profile link.
    public func playlists(ofProfile profileURL: String) async throws -> [PlaylistSummary] {
        let base = profileURL.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        var result: [PlaylistSummary] = []
        var firstError: Error?
        var anyWorked = false
        do {
            let mine = try await ytdlp(["-J", "--flat-playlist", base + "/sets"])
            anyWorked = true
            if let obj = try? JSONSerialization.jsonObject(with: mine.stdout) as? [String: Any] {
                for e in obj["entries"] as? [[String: Any]] ?? [] {
                    guard let u = e["url"] as? String else { continue }
                    result.append(PlaylistSummary(title: e["title"] as? String ?? Self.titleFromURL(u), url: u,
                                                  uploader: obj["uploader"] as? String, kind: .mine))
                }
            }
        } catch { firstError = error }
        do {
            let likes = try await ytdlp(["-J", "--flat-playlist", base + "/likes"])
            anyWorked = true
            if let obj = try? JSONSerialization.jsonObject(with: likes.stdout) as? [String: Any] {
                for e in obj["entries"] as? [[String: Any]] ?? [] {
                    guard let u = e["url"] as? String, u.contains("/sets/") else { continue }
                    result.append(PlaylistSummary(title: e["title"] as? String ?? Self.titleFromURL(u), url: u,
                                                  uploader: nil, kind: .liked))
                }
            }
        } catch { firstError = firstError ?? error }
        // Both failed (no internet, a blocking network, signed out…): say why instead of showing
        // an empty list.
        if !anyWorked, let firstError { throw firstError }
        result.append(PlaylistSummary(title: "My Likes", url: base + "/likes", uploader: nil, kind: .likes))
        return result
    }

    static func titleFromURL(_ u: String) -> String {
        (u.split(separator: "/").last.map(String.init) ?? u).replacingOccurrences(of: "-", with: " ").capitalized
    }

    /// Updates Stickmate's own copy of yt-dlp to the latest release. Returns the new version.
    public func updateYtdlp() async throws -> String {
        let exe = try tools.url(for: .ytdlp)
        guard exe.path.hasPrefix(LibraryPaths.supportDirectory.path) else {
            throw StickmateError.badResponse("This copy of yt-dlp is managed elsewhere (\(exe.path)).")
        }
        _ = try await ProcessRunner.run(exe, ["-U"], allowFailure: true)
        return try await ytdlpVersion()
    }

    public func ytdlpVersion() async throws -> String {
        let out = try await ProcessRunner.run(try tools.url(for: .ytdlp), ["--version"])
        return String(decoding: out.stdout, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: -

    /// Runs yt-dlp. The token goes in a private temporary config file (never on the command
    /// line, where other programs could see it).
    func ytdlp(_ args: [String]) async throws -> ProcessRunner.Output {
        let exe = try tools.url(for: .ytdlp)
        var base = ["--ignore-config", "--no-progress", "--socket-timeout", "30"]
        if let ffmpeg = try? tools.url(for: .ffmpeg) {
            base += ["--ffmpeg-location", ffmpeg.deletingLastPathComponent().path]
        }
        var configFile: URL?
        // The SoundCloud login is only for SoundCloud. Sending it with a YouTube search or download
        // makes yt-dlp try to log in to YouTube with it, which fails.
        let forSoundCloud = !args.contains { $0.hasPrefix("ytsearch") || $0.contains("youtube.com") || $0.contains("youtu.be") || $0.contains("bandcamp.com") }
        if forSoundCloud, let token = oauthToken, !token.isEmpty {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("stickmate-\(UUID().uuidString).conf")
            let contents = "--username oauth\n--password \"\(token)\"\n"
            FileManager.default.createFile(atPath: url.path, contents: Data(contents.utf8),
                                           attributes: [.posixPermissions: 0o600])
            configFile = url
            base += ["--config-locations", url.path]
        }
        defer { if let configFile { try? FileManager.default.removeItem(at: configFile) } }
        let out: ProcessRunner.Output
        do {
            out = try await ProcessRunner.run(exe, base + args)
        } catch StickmateError.processFailed(_, let code, let message) {
            throw Self.friendly(code: code, message: message)
        }
        // yt-dlp doesn't fail when SoundCloud rejects the sign-in: it carries on as a guest, and
        // tracks then look "preview only". Stop and ask to reconnect instead.
        if configFile != nil, Self.signInRejected(stderr: out.stderr) { throw StickmateError.notSignedIn }
        return out
    }

    /// yt-dlp's warning that SoundCloud didn't accept the saved sign-in.
    static func signInRejected(stderr: String) -> Bool {
        let m = stderr.lowercased()
        return m.contains("authorization token is invalid") || (m.contains("continuing as guest") && m.contains("token"))
    }

    /// Turns yt-dlp's errors into something a DJ can act on.
    static func friendly(code: Int32, message: String) -> StickmateError {
        let m = message.lowercased()
        if m.contains("certificate_verify_failed") || m.contains("certificate verify failed") {
            return .trackUnavailable("This Wi-Fi is blocking SoundCloud (it's checking secure connections, like a school or work filter). Switch to your phone's hotspot or home Wi-Fi, then try again.")
        }
        if signInRejected(stderr: message) { return .notSignedIn }     // checked first: as a guest, more fails
        if m.contains("404") || m.contains("not found") || m.contains("unable to download json") && m.contains("404") {
            return .trackUnavailable("This track has been deleted or made private on SoundCloud.")
        }
        if m.contains("geo") || m.contains("not available in your country") {
            return .trackUnavailable("This track is blocked in your country.")
        }
        if m.contains("drm") {
            return .trackUnavailable(TrackStatus.drmMessage)
        }
        if m.contains("401") || m.contains("unauthorized") || (m.contains("login") && (m.contains("invalid") || m.contains("unable") || m.contains("failed")))
            || m.contains("oauth token") {
            return .notSignedIn
        }
        if m.contains("timed out") || m.contains("network") || m.contains("connection") {
            return .trackUnavailable("Couldn't reach SoundCloud. Check your internet connection — Stickmate will retry.")
        }
        return .processFailed(tool: "yt-dlp", code: code,
                              message: message + " — If this keeps happening, try Settings → Helpers → Update yt-dlp.")
    }
}
