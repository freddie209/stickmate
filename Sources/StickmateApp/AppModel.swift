import AppKit
import Foundation
import StickmateCore
import SwiftUI

enum SidebarItem: Hashable {
    case allTracks, needsAttention, lowQuality
    case playlist(String)
}

@MainActor
final class AppModel: ObservableObject {
    let store: LibraryStore
    private(set) var engine: SyncEngine!

    // Library
    @Published var playlists: [PlaylistRecord] = []
    @Published var selection: SidebarItem? = .allTracks
    @Published var tracks: [TrackRecord] = []
    @Published var counts = (all: 0, attention: 0, low: 0)
    @Published var search = ""

    // Activity
    @Published var working: Set<String> = []
    @Published var progress: [String: (done: Int, total: Int)] = [:]
    @Published var syncing: Set<String> = []
    @Published var banner: String?

    // Accounts
    @Published var signedIn = Keychain.load(.soundcloud) != nil
    @AppStorage("soundcloudProfileURL") var profileURL = ""

    // Sheets
    @Published var showSignIn = false
    @Published var showManage = false
    @Published var showAddLink = false
    @Published var findElsewhereFor: TrackRecord?

    // Settings
    @AppStorage("musicFolder") var musicFolder = LibraryPaths.defaultMusicDirectory.path
    @AppStorage("keepLosslessAsAIFF") var keepLosslessAsAIFF = false

    var settings: ProcessorSettings {
        ProcessorSettings(musicDirectory: URL(fileURLWithPath: musicFolder), keepLosslessAsAIFF: keepLosslessAsAIFF)
    }

    init() {
        do {
            store = try LibraryStore.open()
        } catch {
            fatalError("Stickmate couldn't open its library: \(error.localizedDescription)")
        }
        engine = makeEngine()
        reload()
        Task {
            let n = await engine.adoptExistingFiles()
            if n > 0 { banner = "Found \(n) tracks you'd already downloaded." }
            reload()
        }
    }

    private func makeEngine() -> SyncEngine {
        SyncEngine(store: store, settings: settings, tokenProvider: { Keychain.load(.soundcloud) }) { [weak self] change in
            Task { @MainActor in self?.handle(change) }
        }
    }

    /// Settings changed (music folder, AIFF): rebuild the engine with the new settings.
    func settingsChanged() { engine = makeEngine() }

    // MARK: - Reading

    private var reloadScheduled = false

    func reload() {
        playlists = (try? store.playlists()) ?? []
        let all = (try? store.allSyncedTracks()) ?? []
        counts = (all.count, all.filter(\.needsAttention).count, all.filter { $0.quality?.isLowQuality ?? false }.count)
        switch selection ?? .allTracks {
        case .allTracks: tracks = all
        case .needsAttention: tracks = all.filter(\.needsAttention)
        case .lowQuality: tracks = all.filter { $0.quality?.isLowQuality ?? false }
        case .playlist(let id): tracks = (try? store.tracks(in: id)) ?? []
        }
    }

    /// Batches many quick changes (4 parallel downloads) into one refresh.
    private func scheduleReload() {
        guard !reloadScheduled else { return }
        reloadScheduled = true
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(250))
            reloadScheduled = false
            reload()
        }
    }

    private func handle(_ change: SyncEngine.Change) {
        switch change {
        case .playlists, .track: scheduleReload()
        case .working(let id, let on): if on { working.insert(id) } else { working.remove(id) }
        case .progress(let pid, let done, let total): progress[pid] = (done, total)
        }
    }

    var visibleTracks: [TrackRecord] {
        let q = search.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return tracks }
        return tracks.filter { "\($0.artist) \($0.title) \($0.keyCamelot ?? "")".lowercased().contains(q) }
    }

    var syncedPlaylists: [PlaylistRecord] { playlists.filter(\.isSynced) }

    var title: String {
        switch selection ?? .allTracks {
        case .allTracks: "All Tracks"
        case .needsAttention: "Needs Attention"
        case .lowQuality: "Low Quality"
        case .playlist(let id): playlists.first { $0.id == id }?.title ?? "Playlist"
        }
    }

    // MARK: - Actions

    func addPlaylist(url raw: String, kind: PlaylistRecord.Kind = .link) {
        let url = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard url.contains("soundcloud.com") else {
            banner = "That isn't a SoundCloud link. On SoundCloud, open the playlist, click Share and copy the link."
            return
        }
        Task {
            do {
                banner = "Reading playlist…"
                let rec = try await engine.addPlaylist(url: url, kind: kind)
                banner = nil
                selection = .playlist(rec.id)
                reload()
                await sync(rec.id)
            } catch {
                banner = friendly(error)
            }
        }
    }

    /// Adds several playlists one after another (so downloads don't pile up).
    func addPlaylists(_ items: [(String, PlaylistRecord.Kind)]) {
        guard !items.isEmpty else { return }
        Task {
            var added: [String] = []
            for (url, kind) in items {
                do {
                    banner = "Reading “\(url.split(separator: "/").last ?? "")”…"
                    added.append(try await engine.addPlaylist(url: url, kind: kind).id)
                } catch {
                    store.log(url, friendly(error))
                }
            }
            banner = nil
            reload()
            for id in added { await sync(id) }
        }
    }

    func sync(_ playlistID: String, retryLocked: Bool = false) async {
        guard !syncing.contains(playlistID) else { return }
        syncing.insert(playlistID)
        defer { syncing.remove(playlistID); progress[playlistID] = nil; reload() }
        do {
            try await engine.sync(playlistID: playlistID, retryLocked: retryLocked)
        } catch {
            banner = friendly(error)
        }
    }

    func syncAll() {
        Task { for p in syncedPlaylists { await sync(p.id) } }
    }

    func untick(_ id: String, deleteFiles: Bool) {
        Task {
            let n = (try? await engine.untick(playlistID: id, deleteFiles: deleteFiles)) ?? 0
            if deleteFiles { banner = "Removed \(n) file\(n == 1 ? "" : "s"). Tracks still in other playlists were kept." }
            if case .playlist(id) = selection { selection = .allTracks }
            reload()
        }
    }

    func retry(_ t: TrackRecord) { Task { await engine.retry(trackID: t.id); reload() } }

    func attach(file: URL, to t: TrackRecord) {
        Task {
            working.insert(t.id)
            do { try await engine.attach(file: file, toTrack: t.id) } catch { banner = friendly(error) }
            working.remove(t.id)
            reload()
            if let updated = try? store.track(t.id), case .failed(let why) = updated.status, updated.file == nil {
                banner = why
            }
        }
    }

    func chooseFileToAttach(for t: TrackRecord) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.audio]
        panel.message = "Choose the file for “\(t.artist) – \(t.title)”"
        if panel.runModal() == .OK, let url = panel.url { attach(file: url, to: t) }
    }

    func reveal(_ t: TrackRecord) {
        guard let f = t.file else { return }
        NSWorkspace.shared.activateFileViewerSelecting([settings.musicDirectory.appendingPathComponent(f)])
    }

    func open(_ s: String?) { if let s, let u = URL(string: s) { NSWorkspace.shared.open(u) } }

    /// A link dropped anywhere on the window.
    func handleDrop(_ strings: [String]) -> Bool {
        guard let link = strings.first(where: { $0.contains("soundcloud.com") }) else { return false }
        addPlaylist(url: link)
        return true
    }

    // MARK: - Sign-in

    func tokenCaptured(_ token: String, profile: String?) {
        do {
            try Keychain.save(token, for: .soundcloud)
            signedIn = true
            if let profile, !profile.isEmpty { profileURL = profile }
            showSignIn = false
            banner = "Signed in to SoundCloud."
        } catch {
            banner = error.localizedDescription
        }
    }

    func signOut() {
        Keychain.delete(.soundcloud)
        signedIn = false
        banner = "Signed out of SoundCloud."
    }

    func friendly(_ error: Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }
}

// MARK: - Display helpers

extension TrackRecord {
    var lengthText: String {
        guard durationSeconds > 0 else { return "" }
        let s = Int(durationSeconds.rounded())
        return String(format: "%d:%02d", s / 60, s % 60)
    }

    var bpmText: String {
        guard let bpm else { return "" }
        return bpm == bpm.rounded() ? String(Int(bpm)) : String(format: "%.1f", bpm)
    }

    var isLocked: Bool {
        switch status {
        case .unavailable, .previewOnly: !hasFile
        default: false
        }
    }
}
