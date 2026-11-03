import Foundation
import StickmateCore
import SwiftUI

/// One row in the track table.
struct TrackRow: Identifiable, Equatable {
    var id: String              // SoundCloud track ID
    var position: Int
    var state: RowState
    var track: LibraryTrack?

    enum RowState: Equatable { case waiting, working, done }
}

@MainActor
final class AppModel: ObservableObject {
    @Published var signedIn = Keychain.load(.soundcloud) != nil
    @Published var showSignIn = false
    @Published var playlistURL = ""
    @Published var playlistTitle = ""
    @Published var rows: [TrackRow] = []
    @Published var busy = false
    @Published var message: String?
    @Published var lowQualityOnly = false

    let settings = ProcessorSettings()

    var client: SoundCloudClient { SoundCloudClient(oauthToken: Keychain.load(.soundcloud)) }

    var visibleRows: [TrackRow] {
        lowQualityOnly ? rows.filter { $0.track?.quality?.isLowQuality ?? true } : rows
    }

    var summary: String {
        let done = rows.filter { $0.track?.status == .downloaded }.count
        let preview = rows.filter { $0.track?.status == .previewOnly }.count
        let locked = rows.filter { if case .unavailable = $0.track?.status { true } else { false } }.count
        var parts = ["\(done) of \(rows.count) downloaded"]
        if preview > 0 { parts.append("\(preview) preview only") }
        if locked > 0 { parts.append("\(locked) protected") }
        return parts.joined(separator: " · ")
    }

    // MARK: Sign-in

    func tokenCaptured(_ token: String) {
        do {
            try Keychain.save(token, for: .soundcloud)
            signedIn = true
            showSignIn = false
            message = "Signed in to SoundCloud. Download a playlist to get full Go+ tracks and originals."
        } catch {
            message = error.localizedDescription
        }
    }

    func signOut() {
        Keychain.delete(.soundcloud)
        signedIn = false
        message = "Signed out of SoundCloud."
    }

    // MARK: Downloading

    func download() async {
        let url = playlistURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard url.contains("soundcloud.com") else {
            message = "That doesn't look like a SoundCloud link. Copy it from the playlist's Share button."
            return
        }
        busy = true
        message = nil
        defer { busy = false }
        do {
            let client = self.client
            let playlist = try await client.playlist(url: url)
            playlistTitle = playlist.title
            rows = playlist.trackIDs.enumerated().map { TrackRow(id: $1, position: $0 + 1, state: .waiting) }
            let processor = TrackProcessor(client: client, settings: settings)
            let results = try await Downloader(processor: processor, maxParallel: 4).run(
                playlist: playlist,
                onStart: { id in Task { @MainActor in self.update(id) { $0.state = .working } } },
                onResult: { id, track in Task { @MainActor in self.update(id) { $0.state = .done; $0.track = track } } }
            )
            // A track SoundCloud won't give us may already have a copy you approved or attached.
            for (id, t) in results where t.status != .downloaded {
                if let existing = existingFile(forID: id) {
                    update(id) { row in
                        row.track?.file = "Tracks/" + existing.lastPathComponent
                        row.track?.note = "Using the copy you approved earlier."
                    }
                }
            }
            saveManifest(playlist: playlist)
        } catch {
            message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }

    private func update(_ id: String, _ change: (inout TrackRow) -> Void) {
        if let i = rows.firstIndex(where: { $0.id == id }) { change(&rows[i]) }
    }

    private func existingFile(forID id: String) -> URL? {
        let dir = settings.musicDirectory.appendingPathComponent("Tracks")
        return (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil))?
            .first { $0.lastPathComponent.contains("[sc\(id)].") }
    }

    private func saveManifest(playlist: SoundCloudPlaylist) {
        struct Manifest: Codable { var playlist: SoundCloudPlaylist; var tracks: [LibraryTrack] }
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        enc.dateEncodingStrategy = .iso8601
        let m = Manifest(playlist: playlist, tracks: rows.compactMap(\.track))
        let url = settings.musicDirectory.appendingPathComponent("spike-\(LibraryPaths.safeFileName(playlist.title)).json")
        try? enc.encode(m).write(to: url)
    }

    func revealInFinder() {
        NSWorkspace.shared.activateFileViewerSelecting([settings.musicDirectory.appendingPathComponent("Tracks")])
    }
}
