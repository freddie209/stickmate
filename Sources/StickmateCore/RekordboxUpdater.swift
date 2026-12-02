import AppKit
import CryptoKit
import Foundation

/// Keeps the "Stickmate" folder in rekordbox matching the synced playlists.
/// Uses the bundled helper (built on rbox), which backs up rekordbox's library before every change,
/// refuses to write while rekordbox is open, and only edits playlists Stickmate created.
public struct RekordboxUpdater: Sendable {
    public static let bundleID = "com.pioneerdj.rekordboxdj"

    public enum Outcome: Sendable, Equatable {
        case updated(added: Int, removed: Int, reordered: Int, newTracks: Int)
        case noChanges
        case rekordboxOpen
        case notInstalled
        case failed(String)

        public var message: String {
            switch self {
            case .updated(let a, let r, let o, _):
                var parts: [String] = []
                if a > 0 { parts.append("\(a) track\(a == 1 ? "" : "s") added") }
                if r > 0 { parts.append("\(r) removed") }
                if o > 0 { parts.append("order updated") }
                return "rekordbox updated" + (parts.isEmpty ? "." : ": " + parts.joined(separator: ", ") + ".")
            case .noChanges: return "rekordbox is up to date."
            case .rekordboxOpen: return "Quit rekordbox and Stickmate will update it straight away."
            case .notInstalled: return "rekordbox 7 isn't installed."
            case .failed(let why): return "Couldn't update rekordbox: \(why)"
            }
        }
    }

    struct State: Codable {
        var rootFolderId: String?
        var ownedIds: [String] = []
        var playlistIds: [String: String] = [:]
        var usbFolderId: String?
        var usbMirrorIds: [String: String]?
        var planHash: String?
    }

    /// Name of the folder (inside "Stickmate" in rekordbox) that holds exactly the playlists ticked for the USB.
    public static let usbFolderName = "USB"

    let store: LibraryStore
    let musicDirectory: URL
    var stateURL: URL { LibraryPaths.supportDirectory.appendingPathComponent("rekordbox-state.json") }
    var backupDir: URL { LibraryPaths.supportDirectory.appendingPathComponent("rekordbox-backups", isDirectory: true) }

    public init(store: LibraryStore, musicDirectory: URL) {
        self.store = store
        self.musicDirectory = musicDirectory
    }

    public static var isInstalled: Bool {
        FileManager.default.fileExists(atPath: "/Applications/rekordbox 7/rekordbox.app")
    }

    @MainActor public static var isRunning: Bool {
        NSWorkspace.shared.runningApplications.contains { $0.bundleIdentifier == bundleID }
    }

    static func helperURL() -> URL? {
        var candidates: [URL] = []
        if let r = Bundle.main.resourceURL { candidates.append(r.appendingPathComponent("bin/stickmate-rekordbox")) }
        candidates.append(LibraryPaths.supportDirectory.appendingPathComponent("bin/stickmate-rekordbox"))
        candidates.append(FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Developer/Stickmate/Helpers/rekordbox-helper/target/release/rekordbox-helper"))
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    /// Brings rekordbox up to date. Safe to call often: does nothing when nothing changed.
    /// - Parameter usbTicked: Stickmate playlist IDs ticked for the USB, in order (nil = leave the USB folder alone).
    public func update(rekordboxRunning: Bool, force: Bool = false, usbTicked: [String]? = nil) async -> Outcome {
        guard Self.isInstalled else { return .notInstalled }
        guard let helper = Self.helperURL() else { return .failed("the rekordbox helper is missing — reinstall Stickmate") }
        var state = (try? JSONDecoder().decode(State.self, from: Data(contentsOf: stateURL))) ?? State()

        // Nothing synced yet and nothing made before → leave rekordbox completely alone.
        let syncedCount = (try? store.playlists().filter(\.isSynced).count) ?? 0
        if syncedCount == 0 && state.rootFolderId == nil { return .noChanges }

        let plan: [String: Any]
        do { plan = try buildPlan(state: state, usbTicked: usbTicked) } catch { return .failed(error.localizedDescription) }
        let planData = try! JSONSerialization.data(withJSONObject: plan, options: [.sortedKeys])
        // Hash only the content (not the IDs) so "nothing changed" is detected reliably.
        let hashInput: [String: Any] = ["playlists": plan["playlists"] ?? [], "usb": usbTicked ?? []]
        let hash = SHA256.hash(data: try! JSONSerialization.data(withJSONObject: hashInput, options: [.sortedKeys]))
            .map { String(format: "%02x", $0) }.joined()
        if !force, hash == state.planHash { return .noChanges }
        if rekordboxRunning { return .rekordboxOpen }

        let planURL = FileManager.default.temporaryDirectory.appendingPathComponent("stickmate-rb-plan-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: planURL) }
        do {
            try planData.write(to: planURL)
            try FileManager.default.createDirectory(at: backupDir, withIntermediateDirectories: true)
            let out = try await ProcessRunner.run(helper, ["apply", "--plan", planURL.path, "--backup-dir", backupDir.path],
                                                  allowFailure: true)
            guard let obj = try JSONSerialization.jsonObject(with: out.stdout) as? [String: Any] else {
                return .failed("the helper gave no answer")
            }
            if let err = obj["error"] as? String {
                return err.contains("REKORDBOX_RUNNING") ? .rekordboxOpen : .failed(err)
            }
            state.rootFolderId = obj["rootFolderId"] as? String
            state.ownedIds = obj["ownedIds"] as? [String] ?? state.ownedIds
            state.playlistIds = obj["playlistIds"] as? [String: String] ?? state.playlistIds
            if usbTicked != nil {
                state.usbFolderId = obj["usbFolderId"] as? String ?? state.usbFolderId
                state.usbMirrorIds = obj["usbMirrorIds"] as? [String: String] ?? state.usbMirrorIds
            }
            state.planHash = hash
            try JSONEncoder().encode(state).write(to: stateURL, options: .atomic)
            let added = obj["songsAdded"] as? Int ?? 0, removed = obj["songsRemoved"] as? Int ?? 0
            let reordered = obj["playlistsReordered"] as? Int ?? 0, newTracks = obj["tracksAddedToCollection"] as? Int ?? 0
            if added + removed + reordered + (obj["playlistsCreated"] as? Int ?? 0) + (obj["playlistsDeleted"] as? Int ?? 0) == 0 {
                return .noChanges
            }
            return .updated(added: added, removed: removed, reordered: reordered, newTracks: newTracks)
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    /// What the Stickmate folder in rekordbox should contain: every synced playlist, in order,
    /// with the tracks that have a file.
    func buildPlan(state: State, usbTicked: [String]? = nil) throws -> [String: Any] {
        let playlists = try store.playlists().filter(\.isSynced)
        let items: [[String: Any]] = try playlists.map { p in
            let tracks: [[String: Any]] = try store.tracks(in: p.id).compactMap { t in
                guard let f = t.file else { return nil }
                var d: [String: Any] = ["path": musicDirectory.appendingPathComponent(f).path, "title": t.title, "artist": t.artist,
                                        "lengthSeconds": t.durationSeconds]
                if let bpm = t.bpm { d["bpm"] = bpm }
                if let k = t.key { d["key"] = k.musicalName }
                if !t.url.isEmpty { d["comment"] = t.url }
                return d
            }
            var item: [String: Any] = ["key": p.id, "name": p.title, "tracks": tracks]
            if let id = state.playlistIds[p.id] { item["rekordboxId"] = id }
            return item
        }
        var plan: [String: Any] = ["rootFolderName": "Stickmate", "ownedIds": state.ownedIds, "playlists": items]
        if let root = state.rootFolderId { plan["rootFolderId"] = root }
        // Keep the USB folder as it was unless new ticks are given.
        let ticks = usbTicked ?? state.usbMirrorIds.map { m in playlists.map(\.id).filter { m[$0] != nil } }
        if let ticks {
            var usb: [String: Any] = ["name": Self.usbFolderName, "playlistKeys": ticks.filter { id in playlists.contains { $0.id == id } },
                                      "mirrorIds": state.usbMirrorIds ?? [:]]
            if let id = state.usbFolderId { usb["rekordboxId"] = id }
            plan["usbFolder"] = usb
        }
        return plan
    }
}
