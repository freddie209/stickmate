import AppKit
import AVFoundation
import Foundation
import ServiceManagement
import StickmateCore
import SwiftUI
@preconcurrency import UserNotifications

enum SidebarItem: Hashable {
    case allTracks, needsAttention, lowQuality, removed, review
    case usb(String)
    case playlist(String)
}

@MainActor
final class AppModel: ObservableObject {
    static let shared = AppModel()

    let store: LibraryStore
    private(set) var engine: SyncEngine!

    // Library
    @Published var playlists: [PlaylistRecord] = []
    @Published var selection: SidebarItem? = .allTracks
    @Published var tracks: [TrackRecord] = []
    @Published var counts = (all: 0, attention: 0, low: 0, removed: 0)
    @Published var review: [(track: TrackRecord, matches: [MatchRecord])] = []
    @Published var approving = false
    @Published var previewing: String?
    @Published var previewPlaying = false
    private var player: AVPlayer?

    // rekordbox
    @AppStorage("updateRekordbox") var updateRekordbox = true
    @Published var rekordboxStatus: String?
    private var rekordboxPending = false
    private var rekordboxUpdateScheduled = false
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
    @Published var showSetup = false

    // Settings
    @AppStorage("musicFolder") var musicFolder = LibraryPaths.defaultMusicDirectory.path
    /// Your own folder of music that isn't on SoundCloud ("" = none). Stickmate only reads it.
    @AppStorage("myMusicFolder") var myMusicFolder = ""
    var myMusicFolderURL: URL? { myMusicFolder.isEmpty ? nil : URL(fileURLWithPath: myMusicFolder, isDirectory: true) }
    @AppStorage("keepLosslessAsAIFF") var keepLosslessAsAIFF = false
    @AppStorage("syncIntervalHours") var syncIntervalHours = 0        // extra timed syncs; 0 = none (default)
    @AppStorage("syncOnOpen") var syncOnOpen = true
    @AppStorage("syncOnWake") var syncOnWake = true
    @AppStorage("removedBinDays") var removedBinDays = 30
    @AppStorage("openAtLogin") var openAtLogin = true
    @AppStorage("lastAutoSync") private var lastAutoSyncStamp = 0.0

    // Auto-sync status (for the menu bar)
    @Published var signInNeeded = false
    @Published var currentSyncTitle: String?
    /// Playlists still to sync in this "Sync All" (after the current one).
    private var syncQueue: [String] = []
    @Published private(set) var eta = DownloadETA()
    /// New tracks still to download in the playlists after the current one ("Sync All").
    @Published private(set) var waitingLater = 0
    /// Which playlist "Sync All" is on: (3, 10) = the 3rd of 10.
    @Published private(set) var syncPosition: (index: Int, count: Int)?
    var lastSync: Date? { lastAutoSyncStamp > 0 ? Date(timeIntervalSince1970: lastAutoSyncStamp) : nil }
    var nextSync: Date? {
        guard syncIntervalHours > 0 else { return nil }
        return (lastSync ?? Date()).addingTimeInterval(Double(syncIntervalHours) * 3600)
    }
    private var timer: Timer?
    private var signInNotified = false

    var settings: ProcessorSettings {
        ProcessorSettings(musicDirectory: URL(fileURLWithPath: musicFolder), keepLosslessAsAIFF: keepLosslessAsAIFF,
                          removedBinDays: removedBinDays, myMusicFolder: myMusicFolderURL)
    }

    private init() {
        ToolLocator().installUpdatableCopies()
        do {
            store = try LibraryStore.open()
        } catch {
            fatalError("Stickmate couldn't open its library: \(error.localizedDescription)")
        }
        engine = makeEngine()
        reload()
        // First launch → setup wizard. (Existing libraries skip it.)
        if !UserDefaults.standard.bool(forKey: "setupDone") {
            if playlists.isEmpty { showSetup = true } else { UserDefaults.standard.set(true, forKey: "setupDone") }
        }
        Task {
            let n = await engine.adoptExistingFiles()
            if n > 0 { banner = "Found \(n) tracks you'd already downloaded." }
            reload()
            _ = try? await engine.purgeRemovedBin()
            if syncOnOpen { await runSyncAll(auto: true) }
        }
        startScheduler()
        watchRekordboxQuit()
        // Back in Stickmate after adding files in Finder: show them.
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.refreshMyMusic() }
        }
    }

    // MARK: - Automatic sync

    /// Checks every few minutes whether a sync is due; also right after the Mac wakes up.
    private func startScheduler() {
        timer = Timer.scheduledTimer(withTimeInterval: 300, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.syncIfDue() }
        }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(20))     // give Wi-Fi a moment to reconnect
                await self?.syncAfterWake()
            }
        }
    }

    /// Opening the lid syncs, but not more than once every 30 minutes (quick lid-open/close won't keep re-syncing).
    private func syncAfterWake() async {
        guard syncOnWake, syncing.isEmpty else { return }
        if let last = lastSync, Date().timeIntervalSince(last) < 30 * 60 { return }
        await runSyncAll(auto: true)
    }

    private func syncIfDue() async {
        guard syncIntervalHours > 0, syncing.isEmpty, let next = nextSync, next <= Date() else { return }
        await runSyncAll(auto: true)
    }

    /// Syncs every ticked playlist, one after another.
    func runSyncAll(auto: Bool) async {
        guard syncing.isEmpty else { return }
        lastAutoSyncStamp = Date().timeIntervalSince1970
        if myMusicFolderURL != nil { await engine.refreshMyMusicFolder() }
        // Top to bottom in the sidebar. The order is read again before each playlist, so dragging
        // playlists around (or "Download This First") during a sync changes what comes next.
        var done: Set<String> = []
        func remaining() -> [PlaylistRecord] { syncedPlaylists.filter { $0.isFromSoundCloud && !done.contains($0.id) } }
        while let p = remaining().first {
            done.insert(p.id)
            currentSyncTitle = p.title
            syncPosition = (done.count, done.count + remaining().count)
            syncQueue = remaining().map(\.id)
            countWaitingLater(current: p.id)
            await sync(p.id)
            if signInNeeded { break }
        }
        syncQueue = []
        waitingLater = 0
        syncPosition = nil
        currentSyncTitle = nil
        _ = try? await engine.purgeRemovedBin()
        reload()
        await updateRekordboxNow()
    }

    // MARK: - rekordbox

    /// Updates the Stickmate folder in rekordbox (if rekordbox is installed and closed).
    func updateRekordboxNow(force: Bool = false) async {
        guard updateRekordbox, RekordboxUpdater.isInstalled else { return }
        let updater = RekordboxUpdater(store: store, musicDirectory: settings.musicDirectory)
        let outcome = await updater.update(rekordboxRunning: RekordboxUpdater.isRunning, force: force)
        rekordboxStatus = outcome.message
        switch outcome {
        case .rekordboxOpen: rekordboxPending = true
        case .updated: rekordboxPending = false; banner = outcome.message
        case .failed: rekordboxPending = false; banner = outcome.message; store.log("rekordbox", outcome.message)
        default: rekordboxPending = false
        }
    }

    /// Several changes in a row (approving tracks) → one rekordbox update a few seconds later.
    func scheduleRekordboxUpdate() {
        guard !rekordboxUpdateScheduled else { return }
        rekordboxUpdateScheduled = true
        Task {
            try? await Task.sleep(for: .seconds(4))
            rekordboxUpdateScheduled = false
            await updateRekordboxNow()
        }
    }

    private func watchRekordboxQuit() {
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            guard app?.bundleIdentifier == RekordboxUpdater.bundleID else { return }
            Task { @MainActor in
                guard let self, self.rekordboxPending else { return }
                try? await Task.sleep(for: .seconds(3))      // let rekordbox finish writing its library
                await self.updateRekordboxNow()
            }
        }
    }

    // MARK: - Review matches

    func approveAllStrong() {
        guard !approving else { return }
        approving = true
        stopPreview()
        for item in review where item.matches.first?.strong == true { working.insert(item.track.id) }
        Task {
            let n = await engine.approveAllStrong()
            for item in review { working.remove(item.track.id) }
            approving = false
            banner = n == 0 ? "No strong matches to approve." : "Saved \(n) track\(n == 1 ? "" : "s"). They're marked “From YouTube”."
            reload()
            if review.isEmpty, selection == .review { selection = .needsAttention }
            scheduleRekordboxUpdate()
        }
    }

    /// "None of these is right": clear the matches; it stays locked and isn't looked for again.
    func rejectMatches(for t: TrackRecord) {
        stopPreview()
        try? store.rejectMatches(for: t.id)
        reload()
        if review.isEmpty, selection == .review { selection = .needsAttention }
    }

    /// "Brum - Christmas, GROOVE"
    func playlistNames(for t: TrackRecord) -> String {
        ((try? store.playlistTitles(containing: t.id)) ?? []).joined(separator: ", ")
    }

    func use(_ match: MatchRecord, for t: TrackRecord) {
        guard !working.contains(t.id) else { return }      // already saving this one
        stopPreview()
        working.insert(t.id)
        Task {
            try? await engine.attach(candidate: match.candidate, toTrack: t.id)
            working.remove(t.id)
            reload()
            if review.isEmpty, selection == .review { selection = .needsAttention }
            scheduleRekordboxUpdate()
        }
    }

    func togglePreview(_ match: MatchRecord) {
        if previewing == match.url { stopPreview(); return }
        stopPreview()
        previewing = match.url
        Task {
            do {
                let url = try await engine.previewURL(for: match.candidate)
                guard previewing == match.url else { return }
                player = AVPlayer(url: url)
                player?.play()
                previewPlaying = true
            } catch {
                previewing = nil
                banner = "Couldn't play a preview: \(friendly(error))"
            }
        }
    }

    func stopPreview() {
        player?.pause()
        player = nil
        previewing = nil
        previewPlaying = false
    }

    // MARK: - Sign-in expired

    func signInExpired() {
        signInNeeded = true
        banner = "SoundCloud signed you out. Click Sign In to reconnect — your library is safe."
        guard !signInNotified else { return }
        signInNotified = true
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
            guard granted else { return }
            let reconnect = UNNotificationAction(identifier: "reconnect", title: "Reconnect", options: [.foreground])
            center.setNotificationCategories([UNNotificationCategory(identifier: "signin", actions: [reconnect], intentIdentifiers: [])])
            let content = UNMutableNotificationContent()
            content.title = "Stickmate needs you to sign in to SoundCloud again"
            content.body = "Syncing is paused until you reconnect. It takes a few seconds."
            content.categoryIdentifier = "signin"
            center.add(UNNotificationRequest(identifier: "signin", content: content, trigger: nil))
        }
    }

    /// From the notification or menu bar: bring the window forward and open the sign-in sheet.
    func reconnect() {
        showMainWindow()
        showSignIn = true
    }

    // MARK: - Window & login item

    func showMainWindow() {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        if let w = NSApp.windows.first(where: { $0.identifier?.rawValue.hasPrefix("main") == true }) {
            w.makeKeyAndOrderFront(nil)
        } else {
            openMainWindow?()
        }
    }

    /// Set by the UI (needs SwiftUI's openWindow).
    var openMainWindow: (() -> Void)?

    /// Starts Stickmate at login so it can sync in the background. Only for the installed app
    /// (in /Applications), so development copies don't add themselves to Login Items.
    func applyLoginItem() {
        guard Bundle.main.bundlePath.hasPrefix("/Applications/") else { return }
        do {
            if openAtLogin { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            store.log("Open at login", error.localizedDescription)
        }
    }

    var loginItemAvailable: Bool { Bundle.main.bundlePath.hasPrefix("/Applications/") }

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
        let removed = (try? store.removedTracks()) ?? []
        review = (try? store.pendingReview()) ?? []
        counts = (all.count, all.filter(\.needsAttention).count, all.filter { $0.quality?.isLowQuality ?? false }.count, removed.count)
        switch selection ?? .allTracks {
        case .removed: tracks = removed
        case .review: tracks = review.map(\.track)
        case .usb: tracks = []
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
        case .progress(let pid, let done, let total):
            if done > (progress[pid]?.done ?? 0) { eta.trackFinished() }
            progress[pid] = (done, total)
        }
    }

    /// Drag to reorder the SoundCloud playlists in the sidebar. "Sync All" goes top to bottom.
    func movePlaylists(from source: IndexSet, to destination: Int) {
        var ids = syncedPlaylists.filter(\.isFromSoundCloud).map(\.id)
        ids.move(fromOffsets: source, toOffset: destination)
        savePlaylistOrder(ids)
    }

    /// "Download This First": to the top of the list (next up if a sync is running).
    func moveToTop(_ id: String) {
        var ids = syncedPlaylists.filter(\.isFromSoundCloud).map(\.id)
        guard let i = ids.firstIndex(of: id), i > 0 else { return }
        ids.insert(ids.remove(at: i), at: 0)
        savePlaylistOrder(ids)
    }

    private func savePlaylistOrder(_ ids: [String]) {
        try? store.setPlaylistOrder(ids)
        reload()
        if !syncQueue.isEmpty {
            syncQueue = syncedPlaylists.filter { $0.isFromSoundCloud && syncQueue.contains($0.id) }.map(\.id)
        }
    }

    /// Tracks in the playlists still to come in this "Sync All", not counting ones the current playlist will get.
    private func countWaitingLater(current playlistID: String) {
        guard !syncQueue.isEmpty else { waitingLater = 0; return }
        let current = Set((try? store.trackIDs(in: playlistID)) ?? [])
        var seen = Set<String>()
        var later: [TrackRecord] = []
        for id in syncQueue {
            for t in (try? store.tracks(in: id)) ?? [] where !current.contains(t.id) && seen.insert(t.id).inserted { later.append(t) }
        }
        waitingLater = DownloadETA.waitingToDownload(later)
    }

    /// Tracks left to download right now: the current playlist(s), plus later ones in "Sync All".
    var tracksLeftToDownload: Int {
        progress.values.reduce(0) { $0 + max($1.total - $1.done, 0) } + waitingLater
    }

    /// "About 25 min left", once a few tracks have downloaded. nil when not downloading.
    var timeLeftText: String? {
        guard !syncing.isEmpty, !progress.isEmpty else { return nil }
        return eta.timeLeft(remaining: tracksLeftToDownload)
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
        case .removed: "Removed"
        case .review: "Review Matches"
        case .usb: "USB"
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
        // Keep the Mac from going to sleep by itself while downloading (the screen can still turn off and lock).
        let awake = ProcessInfo.processInfo.beginActivity(options: [.idleSystemSleepDisabled, .suddenTerminationDisabled],
                                                          reason: "Downloading your playlists")
        defer {
            ProcessInfo.processInfo.endActivity(awake)
            syncing.remove(playlistID); progress[playlistID] = nil; reload()
        }
        do {
            try await engine.sync(playlistID: playlistID, retryLocked: retryLocked)
            if signInNeeded, Keychain.load(.soundcloud) != nil { signInNeeded = false }
        } catch StickmateError.notSignedIn {
            signInExpired()
        } catch {
            banner = friendly(error)
        }
    }

    func syncAll() {
        Task { await runSyncAll(auto: false) }
    }

    func deleteRemovedNow(_ t: TrackRecord) {
        Task { try? await engine.deleteRemovedNow(t.id); reload() }
    }

    func untick(_ id: String, deleteFiles: Bool) {
        Task {
            let n = (try? await engine.untick(playlistID: id, deleteFiles: deleteFiles)) ?? 0
            if deleteFiles { banner = "Removed \(n) file\(n == 1 ? "" : "s"). Tracks still in other playlists were kept." }
            if case .playlist(id) = selection { selection = .allTracks }
            reload()
        }
    }

    // MARK: - Remove in Stickmate only

    /// Takes tracks out of the selected playlist here (and in rekordbox), never on SoundCloud or Spotify.
    func removeFromPlaylistHere(_ ids: [String]) {
        guard case .playlist(let pid) = selection else { return }
        if pid == LocalFiles.playlistID { removeLocal(ids); return }
        if playlists.first(where: { $0.id == pid })?.kind == .folder {
            banner = "These are files in your music folder. To take one out, move or delete it in Finder (right-click → Show in Finder)."
            return
        }
        for id in ids { try? store.hide(trackID: id, in: pid) }
        let n = ids.count
        banner = "Removed \(n) track\(n == 1 ? "" : "s") from this playlist in Stickmate only — SoundCloud is unchanged. To undo, right-click the playlist → Removed in Stickmate…"
        reload()
        scheduleRekordboxUpdate()
    }

    func putBack(_ id: String, in pid: String) {
        try? store.unhide(trackID: id, in: pid)
        Task { await sync(pid) }     // puts it back in SoundCloud's order (needs internet)
    }

    @Published var hiddenSheetFor: PlaylistRecord?

    func retry(_ t: TrackRecord) { Task { await engine.retry(trackID: t.id); reload() } }

    func attach(file: URL, to t: TrackRecord) {
        Task {
            working.insert(t.id)
            do { try await engine.attach(file: file, toTrack: t.id) } catch { banner = friendly(error) }
            working.remove(t.id)
            reload()
            if let updated = try? store.track(t.id), case .failed(let why) = updated.status, updated.file == nil {
                banner = why
            } else {
                scheduleRekordboxUpdate()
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
        NSWorkspace.shared.activateFileViewerSelecting([LibraryPaths.url(forFile: f, musicDirectory: settings.musicDirectory)])
    }

    func open(_ s: String?) { if let s, let u = URL(string: s) { NSWorkspace.shared.open(u) } }

    /// A link dropped anywhere on the window.
    func handleDrop(_ strings: [String]) -> Bool {
        guard let link = strings.first(where: { $0.contains("soundcloud.com") }) else { return false }
        addPlaylist(url: link)
        return true
    }

    // MARK: - Files from this Mac

    private var droppedFiles: [URL] = []

    /// Audio files (or folders) dropped on the window arrive one by one; gather them for a moment
    /// and add them together.
    func queueDroppedFile(_ url: URL) {
        let first = droppedFiles.isEmpty
        if !droppedFiles.contains(url) { droppedFiles.append(url) }
        guard first else { return }
        Task {
            try? await Task.sleep(for: .milliseconds(300))
            let urls = droppedFiles
            droppedFiles = []
            addLocalFiles(urls)
        }
    }

    func chooseLocalFiles() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.audio, .folder]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        panel.message = "Choose audio files to add to Stickmate (MP3, M4A, WAV, AIFF or FLAC). Stickmate keeps its own copy."
        panel.prompt = "Add"
        if panel.runModal() == .OK { addLocalFiles(panel.urls) }
    }

    func addLocalFiles(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        // With your own music folder chosen, everything not from SoundCloud lives there: copy them in.
        if let root = myMusicFolderURL {
            let r = MyMusicFolder.copyIn(urls, to: root)
            var parts: [String] = []
            if r.added.count == 1 { parts.append("Copied “\(r.added[0])” into \(root.lastPathComponent).") }
            else if r.added.count > 1 { parts.append("Copied \(r.added.count) files into \(root.lastPathComponent).") }
            if r.alreadyThere > 0 { parts.append("\(r.alreadyThere) \(r.alreadyThere == 1 ? "was" : "were") already there.") }
            if !r.problems.isEmpty { parts.append("Couldn't add: " + r.problems.joined(separator: "; ") + ".") }
            if !r.added.isEmpty { parts.append("Reading them now (BPM and key)…") }
            banner = parts.isEmpty ? "There were no audio files in what you added." : parts.joined(separator: " ")
            refreshMyMusic(force: true, select: !r.added.isEmpty)
            return
        }
        let n = LocalFiles.audioFiles(in: urls).count
        guard n > 0 else {
            banner = "There were no audio files in what you added."
            return
        }
        banner = n == 1 ? "Adding your file… (working out BPM and key)" : "Adding \(n) files… (working out BPM and key)"
        Task {
            let r = await engine.addLocalFiles(urls)
            reload()
            var parts: [String] = []
            if r.added.count == 1 { parts.append("Added “\(r.added[0])” to \(LocalFiles.playlistTitle).") }
            else if r.added.count > 1 { parts.append("Added \(r.added.count) files to \(LocalFiles.playlistTitle).") }
            if r.alreadyThere > 0 { parts.append("\(r.alreadyThere) \(r.alreadyThere == 1 ? "was" : "were") already in Stickmate.") }
            if !r.problems.isEmpty { parts.append("Couldn't add: " + r.problems.joined(separator: "; ") + ".") }
            if !r.added.isEmpty {
                parts.append("They'll go into rekordbox and can be ticked for a USB like any playlist.")
                selection = .playlist(LocalFiles.playlistID)
                scheduleRekordboxUpdate()
            }
            banner = parts.joined(separator: " ")
        }
    }

    // MARK: - Your own music folder

    private var lastMyMusicRefresh = Date.distantPast

    func chooseMyMusicFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Use This Folder"
        panel.message = "Choose the folder for your music that isn't on SoundCloud. Music in it shows as a playlist, and each folder inside it becomes its own playlist. Stickmate only reads it — it never changes or deletes your files."
        if !myMusicFolder.isEmpty { panel.directoryURL = myMusicFolderURL }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        myMusicFolder = url.path
        settingsChanged()
        banner = "Reading “\(url.lastPathComponent)”… New songs take a few seconds each (BPM and key)."
        refreshMyMusic(force: true, select: true)
    }

    /// Takes the music-folder playlists out of Stickmate. The folder and its files are untouched.
    func stopUsingMyMusicFolder() {
        let name = myMusicFolderURL?.lastPathComponent ?? "your folder"
        myMusicFolder = ""
        settingsChanged()
        if case .playlist(let id) = selection, playlists.first(where: { $0.id == id })?.kind == .folder { selection = .allTracks }
        refreshMyMusic(force: true)
        banner = "Stopped showing “\(name)”. Nothing in the folder was changed."
    }

    /// Looks for files added or removed in the music folder (quick; only new files take time).
    func refreshMyMusic(force: Bool = false, select: Bool = false) {
        guard force || (myMusicFolderURL != nil && Date().timeIntervalSince(lastMyMusicRefresh) > 5) else { return }
        lastMyMusicRefresh = Date()
        Task {
            let r = await engine.refreshMyMusicFolder()
            reload()
            if select, let first = playlists.first(where: { $0.kind == .folder }), selection == nil || !isMyMusicSelected {
                selection = .playlist(first.id)
            }
            if r.waitingForICloud > 0 {
                banner = "\(r.waitingForICloud) file\(r.waitingForICloud == 1 ? " is" : "s are") downloading from iCloud. They'll appear when they're on this Mac."
            } else if select, banner?.hasPrefix("Reading") == true || banner?.hasSuffix("(BPM and key)…") == true {
                banner = r.added > 0 ? "Added \(r.added) song\(r.added == 1 ? "" : "s") from your music folder." : nil
            }
            if r.added + r.removed > 0 { scheduleRekordboxUpdate() }
        }
    }

    var isMyMusicSelected: Bool {
        if case .playlist(let id) = selection { return playlists.first { $0.id == id }?.kind == .folder }
        return false
    }

    /// Removes files added from this Mac (Stickmate's copies only; the originals stay where they were).
    func removeLocal(_ ids: [String]) {
        Task {
            let n = (try? await engine.removeLocalTracks(ids)) ?? 0
            banner = "Removed \(n) file\(n == 1 ? "" : "s") from Stickmate. Your original\(n == 1 ? " is" : "s are") still on your Mac."
            if (try? store.trackIDs(in: LocalFiles.playlistID))?.isEmpty ?? true, selection == .playlist(LocalFiles.playlistID) {
                selection = .allTracks
            }
            reload()
            scheduleRekordboxUpdate()
        }
    }

    // MARK: - Sign-in

    func tokenCaptured(_ token: String, profile: String?) {
        do {
            try Keychain.save(token, for: .soundcloud)
            signedIn = true
            signInNeeded = false
            signInNotified = false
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

extension PlaylistRecord {
    /// A SoundCloud playlist (not files on this Mac).
    var isFromSoundCloud: Bool { kind != .local && kind != .folder }
}
