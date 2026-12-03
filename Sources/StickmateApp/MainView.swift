import StickmateCore
import SwiftUI
import UniformTypeIdentifiers

struct MainView: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var usb = USBModel.shared

    var body: some View {
        NavigationSplitView {
            Sidebar()
                .navigationSplitViewColumnWidth(min: 200, ideal: 240)
        } detail: {
            VStack(spacing: 0) {
                if model.signInNeeded {
                    HStack {
                        Image(systemName: "person.crop.circle.badge.exclamationmark").foregroundStyle(.orange)
                        Text("SoundCloud signed you out, so syncing is paused.").frame(maxWidth: .infinity, alignment: .leading)
                        Button("Reconnect") { model.showSignIn = true }.buttonStyle(.borderedProminent)
                    }
                    .padding(10).background(.orange.opacity(0.12))
                }
                if !model.syncing.isEmpty {
                    SyncStatusBar()
                }
                if let banner = model.banner {
                    BannerView(text: banner) { model.banner = nil }
                }
                if case .usb(let id) = model.selection {
                    if let v = usb.volumes.first(where: { $0.id == id }) {
                        USBView(volume: v)
                    } else {
                        Text("The stick was unplugged.").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                } else if model.selection == .review {
                    if model.review.isEmpty { EmptyLibraryView() } else { ReviewView() }
                } else if model.visibleTracks.isEmpty {
                    EmptyLibraryView()
                } else {
                    TrackTable()
                }
            }
            .navigationTitle(model.title)
            .navigationSubtitle(subtitle)
            .searchable(text: $model.search, placement: .toolbar, prompt: "Search title, artist or key")
            .toolbar { toolbar }
        }
        .onChange(of: model.selection) {
            model.reload()
            if model.isMyMusicSelected { model.refreshMyMusic() }
        }
        .onChange(of: usb.volumes.map(\.id)) { old, new in
            // A stick was just plugged in: show its screen. Unplugged: leave its screen.
            if let added = new.first(where: { !old.contains($0) }) { model.selection = .usb(added) }
            if case .usb(let id) = model.selection, !new.contains(id) {
                usb.step = .idle
                model.selection = .allTracks
            }
        }
        // Drop a SoundCloud link anywhere in the window to add the playlist,
        // or audio files from the Mac to add them to "From this Mac".
        .onDrop(of: [.fileURL, .url, .plainText], isTargeted: nil) { providers in
            for p in providers {
                _ = p.loadObject(ofClass: URL.self) { url, _ in
                    guard let url else { return }
                    Task { @MainActor in
                        if url.isFileURL { model.queueDroppedFile(url) } else { _ = model.handleDrop([url.absoluteString]) }
                    }
                }
                if p.canLoadObject(ofClass: String.self) {
                    _ = p.loadObject(ofClass: String.self) { s, _ in
                        if let s { Task { @MainActor in _ = model.handleDrop([s]) } }
                    }
                }
            }
            return true
        }
        .sheet(isPresented: $model.showSignIn) {
            SignInView(onToken: { model.tokenCaptured($0, profile: $1) }, onCancel: { model.showSignIn = false })
        }
        .sheet(isPresented: $model.showManage) { ManagePlaylistsView() }
        .sheet(isPresented: $model.showSetup) { SetupWizard().interactiveDismissDisabled() }
        .sheet(isPresented: $model.showAddLink) { AddLinkView() }
        .sheet(item: $model.findElsewhereFor) { FindElsewhereView(track: $0) }
        .sheet(item: $model.hiddenSheetFor) { HiddenTracksView(playlist: $0) }
    }

    private var subtitle: String {
        let n = model.visibleTracks.count
        var s = "\(n) track\(n == 1 ? "" : "s")"
        if case .playlist(let id) = model.selection, let p = model.progress[id] {
            s += " · downloading \(p.done) of \(p.total)"
        }
        return s
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItemGroup {
            Menu {
                Button("SoundCloud Playlist Link…") { model.showAddLink = true }
                Button("Files from This Mac…") { model.chooseLocalFiles() }
                Button(model.myMusicFolder.isEmpty ? "Your Own Music Folder…" : "Change Your Music Folder…") { model.chooseMyMusicFolder() }
            } label: { Label("Add", systemImage: "plus") }
                .help("Add a SoundCloud playlist (⌘N) or audio files from this Mac (⌘O)")
            Button {
                if case .playlist(let id) = model.selection { Task { await model.sync(id) } } else { model.syncAll() }
            } label: { Label("Sync", systemImage: "arrow.triangle.2.circlepath") }
                .help("Download anything new (⌘R)")
                .disabled(!model.syncing.isEmpty)
            Button { model.showManage = true } label: { Label("Manage Playlists", systemImage: "checklist") }
                .help("Choose which SoundCloud playlists are kept on this Mac (⇧⌘M)")
            if model.signedIn {
                Menu {
                    Button("Sign Out of SoundCloud", role: .destructive) { model.signOut() }
                } label: { Label("Signed in", systemImage: "person.crop.circle.badge.checkmark") }
            } else {
                Button { model.showSignIn = true } label: { Label("Sign In", systemImage: "person.crop.circle.badge.plus") }
                    .help("Sign in to SoundCloud for Go+ quality")
            }
        }
    }
}

struct Sidebar: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var usb = USBModel.shared
    @State private var confirmUntick: PlaylistRecord?
    @State private var confirmStopMyMusic = false
    @State private var playlistQuery = ""

    var body: some View {
        List(selection: $model.selection) {
            Section("Library") {
                row("All Tracks", "music.note", model.counts.all).tag(SidebarItem.allTracks)
                if !model.review.isEmpty {
                    row("Review Matches", "checkmark.seal", model.review.count).tag(SidebarItem.review)
                        .help("Copies found for locked tracks, waiting for your OK")
                }
                row("Needs Attention", "exclamationmark.circle", model.counts.attention).tag(SidebarItem.needsAttention)
                row("Low Quality", "waveform.badge.minus", model.counts.low).tag(SidebarItem.lowQuality)
                if model.counts.removed > 0 {
                    row("Removed", "trash", model.counts.removed).tag(SidebarItem.removed)
                        .help("Tracks taken out of your playlists on SoundCloud. Their files are deleted after \(model.removedBinDays) days.")
                }
            }
            Section("USB Sticks") {
                if usb.volumes.isEmpty {
                    Label("Plug in a USB stick", systemImage: "externaldrive.badge.plus").foregroundStyle(.secondary)
                }
                ForEach(usb.volumes) { v in
                    HStack {
                        Label(v.name, systemImage: "externaldrive")
                        Spacer()
                        if !v.isDeckCompatible { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
                    }
                    .tag(SidebarItem.usb(v.id))
                }
            }
            Section("Playlists") {
                if model.syncedPlaylists.count > 6 {
                    HStack(spacing: 4) {
                        Image(systemName: "magnifyingglass").foregroundStyle(.secondary).font(.caption)
                        TextField("Find a playlist", text: $playlistQuery).textFieldStyle(.plain).font(.callout)
                        if !playlistQuery.isEmpty {
                            Button { playlistQuery = "" } label: { Image(systemName: "xmark.circle.fill") }.buttonStyle(.borderless)
                        }
                    }
                    .selectionDisabled()
                }
                ForEach(model.syncedPlaylists.filter { $0.isFromSoundCloud && PlaylistSearch.matches($0.title, query: playlistQuery) }) { p in
                    HStack {
                        Label(p.title, systemImage: p.kind == .likes ? "heart" : "music.note.list").lineLimit(1)
                        Spacer()
                        if let pr = model.progress[p.id] {
                            ProgressView(value: Double(pr.done), total: Double(max(pr.total, 1)))
                                .progressViewStyle(.circular).controlSize(.mini)
                        } else if model.syncing.contains(p.id) {
                            ProgressView().controlSize(.mini)
                        } else {
                            Text("\(p.trackCount)").foregroundStyle(.secondary).monospacedDigit()
                        }
                    }
                    .tag(SidebarItem.playlist(p.id))
                    .contextMenu {
                        Button("Download This First") { model.moveToTop(p.id) }
                            .help("Moves it to the top: Sync goes through playlists from top to bottom")
                        Button("Sync Now") { Task { await model.sync(p.id) } }
                        Button("Try Locked Tracks Again") { Task { await model.sync(p.id, retryLocked: true) } }
                        Button("Open on SoundCloud") { model.open(p.url) }
                        Button("Removed in Stickmate…") { model.hiddenSheetFor = p }
                        Divider()
                        Button("Stop Syncing…") { confirmUntick = p }
                    }
                }
                // Drag to set the order Sync downloads them in (not while searching the list).
                .onMove(perform: playlistQuery.isEmpty ? { model.movePlaylists(from: $0, to: $1) } : nil)
            }
            onThisMac
        }
        .safeAreaInset(edge: .bottom) {
            Button { model.showManage = true } label: {
                Label("Manage Playlists…", systemImage: "checklist").frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.borderless)
            .padding(10)
        }
        .confirmationDialog(confirmUntick.map { "Stop syncing “\($0.title)”?" } ?? "", isPresented: .init(
            get: { confirmUntick != nil }, set: { if !$0 { confirmUntick = nil } }), presenting: confirmUntick) { p in
            Button("Stop and Delete Its Files", role: .destructive) { model.untick(p.id, deleteFiles: true) }
            Button("Stop but Keep Files") { model.untick(p.id, deleteFiles: false) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Tracks that are also in your other playlists are always kept.")
        }
        .confirmationDialog("Stop showing “\(model.myMusicFolderURL?.lastPathComponent ?? "")” in Stickmate?", isPresented: $confirmStopMyMusic) {
            Button("Stop Showing") { model.stopUsingMyMusicFolder() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Its playlists leave Stickmate (and rekordbox's Stickmate folder). The folder and every file in it stay exactly as they are.")
        }
    }

    /// Music that isn't on SoundCloud: your own music folder (one playlist per folder) and files dragged in.
    @ViewBuilder private var onThisMac: some View {
        let mine = model.syncedPlaylists.filter { $0.kind == .folder }
        let dragged = model.syncedPlaylists.filter { $0.kind == .local }
        Section {
            if model.myMusicFolder.isEmpty {
                Button { model.chooseMyMusicFolder() } label: {
                    Label("Choose a folder of your own music…", systemImage: "folder.badge.plus").foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("For music that isn't on SoundCloud. Each folder inside it shows here as a playlist.")
            } else if mine.isEmpty {
                Label("Nothing in “\(model.myMusicFolderURL?.lastPathComponent ?? "")” yet", systemImage: "folder")
                    .foregroundStyle(.secondary)
                    .contextMenu { myMusicMenu }
            }
            ForEach(mine + dragged) { p in
                HStack {
                    Label(p.title, systemImage: p.kind == .local ? "laptopcomputer" : "folder").lineLimit(1)
                    Spacer()
                    if let pr = model.progress[p.id], pr.done < pr.total {
                        ProgressView(value: Double(pr.done), total: Double(max(pr.total, 1)))
                            .progressViewStyle(.circular).controlSize(.mini)
                    } else {
                        Text("\(p.trackCount)").foregroundStyle(.secondary).monospacedDigit()
                    }
                }
                .tag(SidebarItem.playlist(p.id))
                .contextMenu {
                    if p.kind == .local {
                        Button("Add Files…") { model.chooseLocalFiles() }
                        Button("Show in Finder") {
                            NSWorkspace.shared.open(model.settings.musicDirectory.appendingPathComponent(LocalFiles.folderName))
                        }
                    } else {
                        Button("Show in Finder") { NSWorkspace.shared.open(URL(fileURLWithPath: p.url)) }
                        Button("Check for New Files") { model.refreshMyMusic(force: true) }
                        Divider()
                        myMusicMenu
                    }
                }
            }
        } header: {
            Text("On This Mac")
        }
    }

    @ViewBuilder private var myMusicMenu: some View {
        Button("Change Music Folder…") { model.chooseMyMusicFolder() }
        Button("Stop Showing “\(model.myMusicFolderURL?.lastPathComponent ?? "")”…") { confirmStopMyMusic = true }
    }

    private func row(_ title: String, _ icon: String, _ count: Int) -> some View {
        HStack {
            Label(title, systemImage: icon)
            Spacer()
            Text("\(count)").foregroundStyle(.secondary).monospacedDigit()
        }
    }
}

/// While syncing: which playlist, how far, and roughly how long is left.
struct SyncStatusBar: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        let ids = model.syncing
        let names = model.playlists.filter { ids.contains($0.id) }.map(\.title)
        let title = model.currentSyncTitle ?? names.first ?? "your playlists"
        let parts = model.progress.filter { ids.contains($0.key) }.values
        let done = parts.reduce(0) { $0 + $1.done }, total = parts.reduce(0) { $0 + $1.total }
        HStack(spacing: 12) {
            ProgressView().controlSize(.small)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text("Syncing “\(title)”").fontWeight(.medium).lineLimit(1)
                    if let pos = model.syncPosition, pos.count > 1 {
                        Text("· playlist \(pos.index) of \(pos.count)").foregroundStyle(.secondary)
                    }
                }
                if total > 0 {
                    ProgressView(value: Double(done), total: Double(total)).frame(maxWidth: 320)
                }
                Text(detail(done: done, total: total)).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if let left = model.timeLeftText {
                Label(left, systemImage: "clock").font(.callout.weight(.medium)).monospacedDigit()
            }
        }
        .font(.callout)
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(.blue.opacity(0.08))
    }

    private func detail(done: Int, total: Int) -> String {
        guard total > 0 else { return "Checking SoundCloud for new tracks…" }
        var s = "\(done) of \(total) new tracks in this playlist"
        let later = model.waitingLater
        if later > 0 { s += " · \(later) more in the playlists after it" }
        if model.timeLeftText == nil { s += " · working out time left…" }
        return s
    }
}

struct BannerView: View {
    let text: String
    let close: () -> Void
    var body: some View {
        HStack(alignment: .top) {
            Image(systemName: "info.circle").foregroundStyle(.secondary)
            Text(text).frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
            Button(action: close) { Image(systemName: "xmark") }.buttonStyle(.borderless)
        }
        .font(.callout)
        .padding(10)
        .background(.quaternary.opacity(0.5))
    }
}

struct EmptyLibraryView: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "music.note.list").font(.system(size: 48)).foregroundStyle(.tertiary)
            if model.playlists.isEmpty {
                Text("No playlists yet").font(.title2.weight(.semibold))
                Text("Choose your SoundCloud playlists, or drop a playlist link or audio files anywhere in this window.")
                    .foregroundStyle(.secondary).multilineTextAlignment(.center)
                HStack {
                    Button("Choose Playlists…") { model.showManage = true }.controlSize(.large).buttonStyle(.borderedProminent)
                    Button("Add a Link…") { model.showAddLink = true }.controlSize(.large)
                    Button("Add Files…") { model.chooseLocalFiles() }.controlSize(.large)
                }
            } else {
                Text(model.search.isEmpty ? "Nothing here" : "No matches for “\(model.search)”").foregroundStyle(.secondary)
            }
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct AddLinkView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) var dismiss
    @State private var link = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Add a SoundCloud playlist").font(.headline)
            Text("Any public playlist works, including other people's. For a private one, use its secret link (it ends in /s-…).")
                .font(.callout).foregroundStyle(.secondary)
            TextField("https://soundcloud.com/…/sets/…", text: $link).textFieldStyle(.roundedBorder)
                .onSubmit(add)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Add and Download", action: add).keyboardShortcut(.defaultAction).disabled(link.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 480)
        .onAppear {
            if let s = NSPasteboard.general.string(forType: .string), s.contains("soundcloud.com/") { link = s }
        }
    }

    private func add() {
        model.addPlaylist(url: link)
        dismiss()
    }
}


/// Tracks removed from a playlist in Stickmate only, with Put Back.
struct HiddenTracksView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) var dismiss
    let playlist: PlaylistRecord
    @State private var tracks: [TrackRecord] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Removed from “\(playlist.title)” in Stickmate").font(.headline)
            Text("These are still in the playlist on SoundCloud. Stickmate (and rekordbox) leave them out until you put them back.")
                .font(.callout).foregroundStyle(.secondary)
            if tracks.isEmpty {
                Text("Nothing removed.").foregroundStyle(.secondary).padding(.vertical, 20)
            } else {
                List(tracks) { t in
                    HStack {
                        Text("\(t.artist) – \(t.title)").lineLimit(1)
                        Spacer()
                        Button("Put Back") {
                            model.putBack(t.id, in: playlist.id)
                            tracks.removeAll { $0.id == t.id }
                        }
                    }
                }
                .frame(minHeight: 200)
            }
            HStack { Spacer(); Button("Done") { dismiss() }.keyboardShortcut(.defaultAction) }
        }
        .padding(20)
        .frame(width: 520)
        .onAppear { tracks = (try? model.store.hiddenTracks(in: playlist.id)) ?? [] }
    }
}
