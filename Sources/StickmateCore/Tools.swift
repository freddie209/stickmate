import Foundation

/// Finds the helper programs Stickmate uses (yt-dlp, ffmpeg, ffprobe).
///
/// Order: the app's own updatable copy in Application Support → the copy bundled inside
/// Stickmate.app → Homebrew/system (handy while developing).
public struct ToolLocator: Sendable {
    public enum Tool: String, Sendable, CaseIterable { case ytdlp = "yt-dlp", ffmpeg, ffprobe }

    public var supportBin: URL
    public var bundledBin: URL?

    public init(supportBin: URL = LibraryPaths.supportDirectory.appendingPathComponent("bin"),
                bundledBin: URL? = Bundle.main.resourceURL?.appendingPathComponent("bin")) {
        self.supportBin = supportBin
        self.bundledBin = bundledBin
    }

    /// yt-dlp needs updating when SoundCloud changes, and the copy inside the app can't change.
    /// So on first run Stickmate copies it to Application Support, where "Update yt-dlp" works.
    public func installUpdatableCopies() {
        let fm = FileManager.default
        let dest = supportBin.appendingPathComponent(Tool.ytdlp.rawValue)
        guard !fm.isExecutableFile(atPath: dest.path), let bundledBin else { return }
        let src = bundledBin.appendingPathComponent(Tool.ytdlp.rawValue)
        guard fm.isExecutableFile(atPath: src.path) else { return }
        try? fm.createDirectory(at: supportBin, withIntermediateDirectories: true)
        try? fm.copyItem(at: src, to: dest)
    }

    public func url(for tool: Tool) throws -> URL {
        var candidates: [URL] = [supportBin.appendingPathComponent(tool.rawValue)]
        if let bundledBin { candidates.append(bundledBin.appendingPathComponent(tool.rawValue)) }
        candidates += ["/opt/homebrew/bin", "/usr/local/bin",
                       "/Library/Frameworks/Python.framework/Versions/Current/bin"].map {
            URL(fileURLWithPath: $0).appendingPathComponent(tool.rawValue)
        }
        if let found = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0.path) }) {
            return found
        }
        throw StickmateError.toolMissing(tool.rawValue)
    }
}

public enum StickmateError: LocalizedError, Equatable {
    case toolMissing(String)
    case processFailed(tool: String, code: Int32, message: String)
    case badResponse(String)
    case notSignedIn
    case trackUnavailable(String)

    public var errorDescription: String? {
        switch self {
        case .toolMissing(let t):
            "Stickmate couldn't find its \(t) helper. Reinstall Stickmate, or use Settings → Helpers → Repair."
        case .processFailed(let tool, let code, let msg):
            "\(tool) stopped with an error (\(code)). \(msg)"
        case .badResponse(let s):
            "SoundCloud sent something unexpected: \(s)"
        case .notSignedIn:
            "You're not signed in to SoundCloud. Click Reconnect to sign in again."
        case .trackUnavailable(let s):
            s
        }
    }
}

/// Runs a command-line tool and collects its output, without blocking a thread.
public enum ProcessRunner {
    public struct Output: Sendable {
        public var status: Int32
        public var stdout: Data
        public var stderr: String
    }

    @discardableResult
    public static func run(_ executable: URL, _ arguments: [String], environment: [String: String]? = nil,
                           allowFailure: Bool = false) async throws -> Output {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        if let environment {
            process.environment = ProcessInfo.processInfo.environment.merging(environment) { $1 }
        }
        let outPipe = Pipe(), errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe
        process.standardInput = FileHandle.nullDevice

        // Read pipes concurrently so big outputs (decoded audio, JSON) can't deadlock.
        let outTask = Task.detached { outPipe.fileHandleForReading.readDataToEndOfFile() }
        let errTask = Task.detached { errPipe.fileHandleForReading.readDataToEndOfFile() }

        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                process.terminationHandler = { _ in cont.resume() }
                do { try process.run() } catch { process.terminationHandler = nil; cont.resume(throwing: error) }
            }
        } onCancel: {
            if process.isRunning { process.terminate() }
        }

        let out = await outTask.value
        let err = String(decoding: await errTask.value, as: UTF8.self)
        let result = Output(status: process.terminationStatus, stdout: out, stderr: err)
        if result.status != 0 && !allowFailure {
            let lastLines = err.split(separator: "\n").suffix(3).joined(separator: " ")
            throw StickmateError.processFailed(tool: executable.lastPathComponent, code: result.status,
                                               message: lastLines)
        }
        return result
    }
}

/// Where Stickmate keeps things on disk.
public enum LibraryPaths {
    public static var supportDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Stickmate", isDirectory: true)
    }

    /// Default music folder (the user can change it in setup).
    public static var defaultMusicDirectory: URL {
        FileManager.default.urls(for: .musicDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Stickmate", isDirectory: true)
    }

    /// Makes a string safe as a file name on macOS *and* FAT/exFAT USB sticks.
    /// Where a track's file is. Files Stickmate made are stored relative to the music folder;
    /// files in your own music folder are stored as full paths (and are never deleted by Stickmate).
    public static func url(forFile f: String, musicDirectory: URL) -> URL {
        f.hasPrefix("/") ? URL(fileURLWithPath: f) : musicDirectory.appendingPathComponent(f)
    }

    /// Only files inside Stickmate's music folder may be deleted by Stickmate.
    public static func deletableURL(forFile f: String, musicDirectory: URL) -> URL? {
        f.hasPrefix("/") ? nil : musicDirectory.appendingPathComponent(f)
    }

    public static func safeFileName(_ s: String, maxLength: Int = 120) -> String {
        let bad = CharacterSet(charactersIn: "/\\:*?\"<>|").union(.controlCharacters)
        var r = s.components(separatedBy: bad).joined(separator: " ")
        r = r.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: " ."))
        if r.isEmpty { r = "Untitled" }
        if r.count > maxLength { r = String(r.prefix(maxLength)).trimmingCharacters(in: .whitespaces) }
        return r
    }
}
