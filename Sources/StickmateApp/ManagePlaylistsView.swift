import StickmateCore
import SwiftUI

/// Tick the SoundCloud playlists to keep on this Mac. Nothing downloads until you click Done.
struct ManagePlaylistsView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) var dismiss

    @State private var summaries: [PlaylistSummary] = []
    @State private var counts: [String: Int] = [:]
    @State private var ticked: Set<String> = []          // by URL
    @State private var initiallyTicked: Set<String> = []
    @State private var loading = false
    @State private var error: String?
    @State private var profileField = ""
    @State private var askDelete = false
    @State private var query = ""

    private static let mbPerTrack = 9.0   // ~5 min at 256 kbps

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if model.profileURL.isEmpty {
                profilePrompt
            } else if loading && summaries.isEmpty {
                ProgressView("Reading your SoundCloud playlists…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                list
            }
            Divider()
            footer
        }
        .frame(width: 640, height: 620)
        .task { await load() }
        .confirmationDialog("Delete the downloaded files of the playlists you unticked?", isPresented: $askDelete) {
            Button("Delete Files", role: .destructive) { apply(deleteFiles: true) }
            Button("Keep Files") { apply(deleteFiles: false) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Tracks that are also in a playlist you're keeping are never deleted.")
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Choose Playlists").font(.title2.weight(.semibold))
            Text("Ticked playlists are downloaded to this Mac and kept up to date. This is separate from what goes on a USB stick.")
                .font(.callout).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
    }

    private var profilePrompt: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Which SoundCloud profile is yours?").font(.headline)
            Text("On SoundCloud, click your name at the top right → Profile, then copy the address from the browser bar.")
                .font(.callout).foregroundStyle(.secondary)
            HStack {
                TextField("https://soundcloud.com/your-name", text: $profileField).textFieldStyle(.roundedBorder)
                Button("Find My Playlists") {
                    model.profileURL = Self.cleanProfile(profileField)
                    Task { await load() }
                }
                .disabled(!profileField.contains("soundcloud.com/"))
            }
            Spacer()
        }
        .padding(16)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private var list: some View {
        VStack(spacing: 0) {
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search your playlists", text: $query).textFieldStyle(.plain)
                if !query.isEmpty { Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }.buttonStyle(.borderless) }
            }
            .padding(8).background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 7)).padding(.horizontal, 16).padding(.vertical, 8)
            playlistList
        }
    }

    private var playlistList: some View {
        List {
            ForEach(PlaylistRecord.Kind.allSectioned, id: \.self) { kind in
                let items = summaries.filter { $0.kind == kind && PlaylistSearch.matches($0.title, query: query) }
                if !items.isEmpty {
                    Section(kind.sectionTitle) {
                        ForEach(items) { s in row(s) }
                    }
                }
            }
            let extra = model.playlists.filter { p in p.kind == .link && !summaries.contains { $0.url == p.url } && PlaylistSearch.matches(p.title, query: query) }
            if !extra.isEmpty {
                Section("Added by link") {
                    ForEach(extra) { p in
                        row(PlaylistSummary(title: p.title, url: p.url, uploader: p.uploader, kind: .link), count: p.trackCount)
                    }
                }
            }
        }
        .overlay { if let error { Text(error).foregroundStyle(.red).padding() } }
    }

    private func row(_ s: PlaylistSummary, count: Int? = nil) -> some View {
        let n = count ?? counts[s.url]
        return Toggle(isOn: Binding(get: { ticked.contains(s.url) }, set: { on in
            if on { ticked.insert(s.url) } else { ticked.remove(s.url) }
        })) {
            HStack {
                Image(systemName: s.kind == .likes ? "heart.fill" : "music.note.list").foregroundStyle(.secondary).frame(width: 18)
                VStack(alignment: .leading, spacing: 1) {
                    Text(s.title).lineLimit(1)
                    if let up = s.uploader, s.kind == .liked { Text(up).font(.caption).foregroundStyle(.secondary) }
                }
                Spacer()
                if let n {
                    Text("\(n) tracks · \(Self.size(Double(n) * Self.mbPerTrack))").font(.callout).foregroundStyle(.secondary).monospacedDigit()
                } else {
                    ProgressView().controlSize(.mini)
                }
            }
        }
        .toggleStyle(.checkbox)
    }

    private var footer: some View {
        HStack {
            let total = ticked.reduce(0.0) { acc, url in acc + Double(counts[url] ?? model.playlists.first { $0.url == url }?.trackCount ?? 0) * Self.mbPerTrack }
            VStack(alignment: .leading, spacing: 2) {
                Text("\(ticked.count) playlist\(ticked.count == 1 ? "" : "s") · about \(Self.size(total))").font(.callout)
                Text("\(Self.size(Self.freeSpaceMB(at: model.settings.musicDirectory))) free on this Mac").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if !model.profileURL.isEmpty {
                Button("Change Profile") { model.profileURL = ""; summaries = [] }.buttonStyle(.link)
            }
            Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
            Button("Done") {
                if !initiallyTicked.subtracting(ticked).isEmpty { askDelete = true } else { apply(deleteFiles: false) }
            }
            .keyboardShortcut(.defaultAction)
        }
        .padding(16)
    }

    // MARK: -

    private func load() async {
        let synced = Set(model.playlists.filter { $0.isSynced && $0.isFromSoundCloud }.map(\.url))
        ticked = synced
        initiallyTicked = synced
        guard !model.profileURL.isEmpty else { return }
        loading = true
        defer { loading = false }
        let client = SoundCloudClient(oauthToken: Keychain.load(.soundcloud))
        do {
            summaries = try await client.playlists(ofProfile: model.profileURL)
            error = nil
        } catch {
            self.error = model.friendly(error)
            return
        }
        // Track counts, a few at a time.
        await withTaskGroup(of: (String, Int?).self) { group in
            var it = summaries.makeIterator()
            func next() { if let s = it.next() { group.addTask { (s.url, try? await client.playlist(url: s.url).trackIDs.count) } } }
            for _ in 0..<4 { next() }
            while let (url, n) = await group.next() {
                if let n { counts[url] = n }
                next()
            }
        }
    }

    private func apply(deleteFiles: Bool) {
        let add = ticked.subtracting(initiallyTicked)
        let remove = initiallyTicked.subtracting(ticked)
        for url in remove {
            if let p = model.playlists.first(where: { $0.url == url }) { model.untick(p.id, deleteFiles: deleteFiles) }
        }
        let items = add.map { url in (url, summaries.first { $0.url == url }?.kind ?? .link) }
        model.addPlaylists(items)
        dismiss()
    }

    static func cleanProfile(_ s: String) -> String {
        var t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        if let q = t.firstIndex(of: "?") { t = String(t[..<q]) }
        let parts = t.components(separatedBy: "soundcloud.com/")
        guard parts.count == 2, let user = parts[1].split(separator: "/").first else { return t }
        return "https://soundcloud.com/\(user)"
    }

    static func size(_ mb: Double) -> String {
        mb >= 1000 ? String(format: "%.1f GB", mb / 1000) : "\(Int(mb)) MB"
    }

    static func freeSpaceMB(at url: URL) -> Double {
        let v = try? FileManager.default.homeDirectoryForCurrentUser
            .resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return Double(v?.volumeAvailableCapacityForImportantUsage ?? 0) / 1_000_000
    }
}

extension PlaylistRecord.Kind {
    static let allSectioned: [PlaylistRecord.Kind] = [.mine, .liked, .likes]
    var sectionTitle: String {
        switch self {
        case .mine: "Your playlists"
        case .liked: "Playlists you've liked"
        case .likes: "Your Likes"
        case .link: "Added by link"
        case .local: LocalFiles.playlistTitle
        case .folder: "Your music folder"
        }
    }
}
